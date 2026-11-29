# windoof-wine

Self-contained Wine runtimes for [WinDoof](https://github.com/mkloubert/windoof-on-mac-poc),
built from the official **CrossOver FOSS sources** by CodeWeavers.

Why our own build? DXMT (Direct3D 10/11 on Metal) needs a Wine whose
`winemac.drv` exports a few functions. CrossOver-based Wine (24 or newer)
does this. Upstream Wine does not.

## What a build contains

- Wine for macOS x86_64 (runs through Rosetta 2 on Apple Silicon),
  new WoW64 mode (64-bit and 32-bit Windows programs).
- All libraries it needs (`lib/*.dylib`), built as x86_64: gmp and
  freetype (from the CrossOver tarball), nettle 3.10.2, libtasn1 4.21.0 and gnutls 3.8.14
  (official releases, checksums pinned), SDL2 2.32.10 for game controllers
  (official release, GPG signature checked, checksum pinned), and MoltenVK
  (official release).
- GStreamer 1.28.9 with GLib and FFmpeg (libav), from the official macOS
  packages of gstreamer.freedesktop.org (only the LGPL parts, checksums
  pinned). Wine needs it to play videos (game intros, cut scenes) through
  Media Foundation and DirectShow. The packages are only unpacked, never
  installed.
- Wine Mono and Wine Gecko, so new prefixes do not ask to download them.
- A few Wine patches from `patches/` (see `patches/README.md`), for example
  so that videos show up with DXMT.

Paths are relative (`@rpath`), so the archive works on any Mac without
Homebrew or an installed GStreamer.

Every build is checked before it is published (`scripts/verify.sh`):
no Homebrew paths are left, `winemac.so` exports the DXMT functions, a
new prefix runs `cmd /c ver`, the bundled GStreamer finds its own MP4,
H.264 and AAC plugins, and `winebus.so` (game controllers) loads the bundled
SDL2.

## Make a new build

1. Download the newest `crossover-sources-<version>.tar.gz` from
   https://media.codeweavers.com/pub/crossover/source/ (in your browser).
2. Get its SHA-256: `shasum -a 256 crossover-sources-<version>.tar.gz`
3. If GitHub cannot download from CodeWeavers (the site may block
   scripts), upload the file to a release of this repo (for example a
   release named `sources`) and use that URL.
4. Actions → **Build Wine** → **Run workflow**, and fill in:
   - `source_url`: the URL of the tarball
   - `source_sha256`: its SHA-256
   - `mode`: `build`
   - `version`: for example `cx26.3.0-1`
5. A build takes about 1–2 hours (it downloads about 1 GB of GStreamer
   packages and needs about 5 GB of free disk space). When it passes, a release with
   `windoof-wine-<version>-x86_64.tar.xz` and its `.sha256` is created.

### Only replace GStreamer (repack, a few minutes)

When only the GStreamer parts changed (`scripts/fetch-gstreamer.sh` or
`scripts/relocate-gstreamer.sh`), Wine does not have to be built again:

- `mode`: `repack`
- `base_release`: an existing release of this repo, for example `cx26.3.0-4`
- `version`: the new tag, for example `cx26.3.0-5`
- `source_url` and `source_sha256` stay empty

The workflow downloads the base archive (and checks its `.sha256`), replaces
its GStreamer, runs `scripts/verify.sh` and publishes the new release. Wine,
its libraries and `patches/` come unchanged from the base release. After a
change to Wine, to `patches/` or to `build.sh`, use `mode: build`.

If it fails, open the run, download the artifact `build-<version>`
(`configure.out`, `config.log`, `make.log`, ...).

### Build on your own Mac (self-hosted runner)

Choose `runner: self-hosted` when you start the workflow. On Apple Silicon
the build runs through Rosetta 2. Homebrew is only used for build **tools**
(your normal arm64 Homebrew is fine). All libraries (gmp, nettle, libtasn1, gnutls, SDL2,
freetype) are built as x86_64 during the build, and MoltenVK comes from its
official universal release.

One-time setup, as the user who owns Homebrew:

```sh
softwareupdate --install-rosetta --agree-to-license
brew install bison flex pkgconf mingw-w64 autoconf automake libtool cmake gh
```

`gh` is only used to publish the release. The workflow passes its own token,
so you do not need to run `gh auth login` for the runner.

If the runner runs as a different user, that user only needs read access to
Homebrew. The workflow skips `brew install` when all tools are there.

## Add a build to the windoof index

In `index/index.toml` of windoof:

```toml
[[runtime]]
id = "windoof-wine-cx26.3.0-1"
url = "https://github.com/mkloubert/windoof-wine/releases/download/cx26.3.0-1/windoof-wine-cx26.3.0-1-x86_64.tar.xz"
sha256 = "<from the .sha256 file>"
root = "wine"
wine_bin = "bin/wine"
wineserver_bin = "bin/wineserver"
arch = "x86_64"
default = true

[runtime.capabilities]
wine_base = "cx26.3.0"
wow64_new = true
backends = ["wined3d", "dxmt"]
requires_rosetta = true
min_macos = "26.0"
```

## KosmicKrisp build

windoof's DXVK backend (Direct3D 8–11 on Vulkan) needs a Vulkan driver that
Wine (x86_64, under Rosetta 2) can load. This repo builds one: the Khronos
Vulkan loader and Mesa's **KosmicKrisp** driver (Vulkan on Metal), both as
x86_64, self-contained and relocatable. The pins (Mesa commit, Khronos tags
and commits) are in `scripts/build-kosmickrisp.sh`, and the Mesa patches are
in `patches/mesa/` (see `patches/README.md`).

The archive `windoof-kosmickrisp-<version>-x86_64.tar.xz` contains:

```
kosmickrisp/lib/libvulkan.1.dylib                       Vulkan loader
kosmickrisp/lib/libvulkan_kosmickrisp.dylib             KosmicKrisp driver
kosmickrisp/share/vulkan/icd.d/kosmickrisp_icd.json     ICD file (relative library_path)
kosmickrisp/share/licenses/                             license texts
```

### Requirements

- A Mac with **Apple Silicon** and **macOS 26 or newer** (KosmicKrisp needs
  Metal 4). An Intel Mac cannot run the checks.
- Xcode 26 (macOS 26 SDK) and Rosetta 2.
- A self-hosted runner on that Mac (see "Build on your own Mac" above).
  Homebrew is only used for build tools:

  ```sh
  softwareupdate --install-rosetta --agree-to-license
  brew install meson ninja cmake bison flex pkgconf python llvm libclc spirv-llvm-translator spirv-tools gh
  ```

  llvm and the SPIR-V tools are only used to build Mesa's CL compilers
  natively (arm64) during the build. They are never shipped.

### Start a build

Actions → **Build KosmicKrisp** → **Run workflow**, and fill in:

- `version`: for example `kk27.0.0-devel-681b4df-1` (Mesa version, short
  Mesa commit, and a counter for your own rebuilds)
- `publish`: create the release when everything passes (default: on)

The workflow runs `scripts/build-kosmickrisp.sh`, then
`scripts/verify-kosmickrisp.sh`, and publishes a release `<version>` with
`windoof-kosmickrisp-<version>-x86_64.tar.xz` and its `.sha256`. If it
fails, download the artifact `kk-<version>` (build logs, `verify.log`, the unverified build,
`build-info.txt`).

`verify-kosmickrisp.sh` checks that every file is x86_64, signed and free of
Homebrew or absolute paths. Then it builds a small probe (`scripts/kkprobe.c`)
and runs it through the bundled loader, with only `VK_DRIVER_FILES` set to the
ICD file. It creates the instance like Wine does, without portability
enumeration. The probe must find the KosmicKrisp device, the features DXVK
needs (`fillModeNonSolid`, `geometryShader` and `depthClipEnable`) and the
extensions for presenting (`VK_KHR_surface`, `VK_EXT_metal_surface` or
`VK_MVK_macos_surface`, and the device extension `VK_KHR_swapchain`).

### When the probe reports "no Vulkan device"

The probe needs a Metal device. A runner that runs as a background service
(without a GUI session) may not have one. The check then fails with
"no Vulkan device" and the loader's own messages. The build itself is kept:
the step "Pack for manual check" always packs it as
`windoof-kosmickrisp-<version>-x86_64-UNVERIFIED.tar.xz` into the artifact
`kk-<version>` (folder `dist-unverified/`, with its `.sha256` and
`build-info.txt`). It is never published by the workflow.

Check it by hand:

1. Log in on the Mac (a normal GUI session) and open Terminal.
2. Download the artifact `kk-<version>` from the failed run and unpack it,
   for example to `~/kk-check`. Then unpack the build:

   ```sh
   cd ~/kk-check/dist-unverified
   shasum -a 256 -c windoof-kosmickrisp-<version>-x86_64-UNVERIFIED.tar.xz.sha256
   tar -xJf windoof-kosmickrisp-<version>-x86_64-UNVERIFIED.tar.xz
   ```

   This creates `~/kk-check/dist-unverified/kosmickrisp/`.
3. Go to the top folder of your checkout of this repo (the folder with
   `scripts/` in it) and run the check:

   ```sh
   cd ~/path/to/windoof-wine
   arch -x86_64 /bin/bash scripts/verify-kosmickrisp.sh ~/kk-check/dist-unverified/kosmickrisp
   ```

4. If the loader messages say the driver could not be loaded, or a feature
   is missing, the build is broken: do not use it.

Do not add a build to the windoof index before this check prints
`VERIFY OK`. When it does, publish it by hand (as for Wine). The release
file must not have `-UNVERIFIED` in its name:

```sh
cd ~/kk-check/dist-unverified
V=<version>
mv "windoof-kosmickrisp-$V-x86_64-UNVERIFIED.tar.xz" "windoof-kosmickrisp-$V-x86_64.tar.xz"
shasum -a 256 "windoof-kosmickrisp-$V-x86_64.tar.xz" > "windoof-kosmickrisp-$V-x86_64.tar.xz.sha256"
gh release create "$V" "windoof-kosmickrisp-$V-x86_64.tar.xz" "windoof-kosmickrisp-$V-x86_64.tar.xz.sha256" \
  --repo mkloubert/windoof-wine --title "KosmicKrisp $V" --notes-file build-info.txt
```

Then add the licenses and the patch credit to the release notes (copy them
from an earlier KosmicKrisp release, or see "License" below).

### Add it to the windoof index

The release notes contain the full entry. In `index/index.toml` of windoof:

```toml
[[component]]
name = "kosmickrisp"
version = "kk27.0.0-devel-681b4df-1"
source = "url"
url = "https://github.com/mkloubert/windoof-wine/releases/download/kk27.0.0-devel-681b4df-1/windoof-kosmickrisp-kk27.0.0-devel-681b4df-1-x86_64.tar.xz"
sha256 = "<from the .sha256 file>"
root = "kosmickrisp"
default = true
env = { CX_LIBVULKAN = "{dir}/lib/libvulkan.1.dylib", CX_ACTIVE_GRAPHICS_BACKEND = "wined3d", VK_DRIVER_FILES = "{dir}/share/vulkan/icd.d/kosmickrisp_icd.json" }
```

`{dir}` is the folder where windoof installs the component. Wine loads the
loader from `CX_LIBVULKAN`, and the loader loads only the driver from
`VK_DRIVER_FILES`. Existing runtime entries stay unchanged.

## Steam webhelper fix

`steamfix/` holds our own small `winmm.dll` proxy. It fixes the black Steam
window on macOS: it adds `--in-process-gpu` to Steam's browser
(`steamwebhelper.exe`) and changes no Steam file. The workflow
**Build Steam webhelper fix** builds and tests it on a GitHub-hosted Ubuntu
runner and publishes the release `whfix-<n>`. See
[`steamfix/README.md`](steamfix/README.md).

## License

The build scripts are licensed under the GNU Affero General Public License
v3.0 or later (`LICENSE`). Wine itself is licensed under the GNU LGPL 2.1
or later. GStreamer, GLib and the FFmpeg build in it are LGPL as well (source:
https://gstreamer.freedesktop.org/src/). The release notes of every build link
to the exact sources.

The KosmicKrisp builds contain Mesa (MIT), the Khronos Vulkan-Loader
(Apache-2.0) and SPIRV-Tools (Apache-2.0). Their license texts are in
`kosmickrisp/share/licenses/` of the archive.
