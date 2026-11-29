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

## License

The build scripts are licensed under the GNU Affero General Public License
v3.0 or later (`LICENSE`). Wine itself is licensed under the GNU LGPL 2.1
or later. GStreamer, GLib and the FFmpeg build in it are LGPL as well (source:
https://gstreamer.freedesktop.org/src/). The release notes of every build link
to the exact sources.
