# Steam webhelper fix (`winmm.dll` proxy)

A small 64-bit `winmm.dll` for Wine. It fixes the black Steam window on
macOS. windoof installs it in its `steam` prefix (component
`steam-webhelper`).

## Why

Steam's window is drawn by Chromium (`steamwebhelper.exe`). Chromium draws
in a separate GPU process into a window of the browser process. Wine's
macOS driver cannot show what one process draws into a window of another
process, so the window stays black. With `--in-process-gpu` Chromium draws
in the browser process, and Wine can show it.

Steam has no way to pass that flag to its browser. So this DLL adds it.
Steam's own files are not changed, so Steam can still update itself.

## What it does

windoof sets it up like this in the prefix:

- `system32\winmm.dll` is this proxy.
- `system32\winmm_orig.dll` is Wine's own (builtin) `winmm.dll`, copied
  from the runtime (`lib/wine/x86_64-windows/winmm.dll`).
- `HKEY_CURRENT_USER\Software\Wine\AppDefaults\steamwebhelper.exe\DllOverrides`:
  `winmm` = `native,builtin` (`REG_SZ`).

So only `steamwebhelper.exe` loads the proxy. Every other program keeps
Wine's builtin `winmm.dll`.

When the proxy is loaded, it checks, before the program's own code runs:

- the exe's base name is `steamwebhelper.exe` (case does not matter),
- the command line has no `--type=` (so it is the main browser process,
  not a renderer, GPU or utility child),
- the command line has no `--in-process-gpu` yet.

Only then does it add ` --in-process-gpu` to the end of the command line.
`GetCommandLineW` and `GetCommandLineA` both return the new line. In every
other case it does nothing. Every `winmm` function is forwarded to
`winmm_orig.dll`.

Wine's kernelbase keeps its own copies of the command line pointers, so
changing the PEB is not enough. The proxy also replaces those copies in the
data sections of `kernelbase.dll` (data only, no code is patched). See the
comment at the top of `winmm-proxy.c`.

## Files

| File | What |
|---|---|
| `winmm-proxy.c` | the proxy |
| `winmm.spec` | Wine's `dlls/winmm/winmm.spec`, copied unchanged (see below) |
| `gen-def.sh` | makes `winmm.def` from `winmm.spec` |
| `winmm.def` | the export list (generated, checked in; do not edit by hand) |
| `build.sh` | builds the DLL and the test program with mingw-w64 |
| `test/cmdline.c` | test program: prints its command lines |
| `test/run-tests.sh` | runs the test program under Wine in a new prefix |
| `test/stub-proxy.c` | a proxy that does nothing, to show that the tests fail without the fix |

### Where `winmm.spec` comes from

`winmm.spec` is copied unchanged from `sources/wine/dlls/winmm/winmm.spec`
of `crossover-sources-26.3.0.tar.gz`
(https://media.codeweavers.com/pub/crossover/source/, sha256
`ac99c8ca4b3848f3e81784135f023df266b61c2345726ea55a50b3e030dd6872`,
Wine 11.0). Our runtimes `cx26.3.0-*` are built from that tarball. The file
is part of Wine and keeps Wine's license, the GNU LGPL 2.1 or later.
Its sha256 is
`8139149e997e90aad0a0bdab62eb7b38da46c029f840d395e253128c996def4f`
(pinned in the workflow).

## Build and test

You need mingw-w64 (`x86_64-w64-mingw32-gcc`). For the tests you need a
64-bit Wine. On Ubuntu:

```sh
sudo apt-get install gcc-mingw-w64-x86-64 wine wine64 xvfb xauth
bash steamfix/build.sh out
xvfb-run -a bash steamfix/test/run-tests.sh out
```

`build.sh` writes:

```
out/steam-webhelper/x86_64-windows/winmm.dll
out/steam-webhelper/LICENSE
out/steam-webhelper/README.md
out/test/cmdline.exe
```

`run-tests.sh` makes a temporary prefix, installs the proxy as windoof does,
and checks:

- a copy named `steamwebhelper.exe` prints a W and an A command line, both
  with `--in-process-gpu` at the end, exactly once (also after a second
  start, after loading `winmm.dll` again, and for `SteamWebHelper.EXE` in a
  folder with a space);
- `steamwebhelper.exe --type=renderer` prints its line unchanged;
- `steamwebhelper.exe --in-process-gpu` does not get the flag twice;
- `other.exe` and `notsteamwebhelper.exe` print their lines unchanged, even
  with the proxy loaded;
- `plain.exe` (no override) keeps Wine's builtin `winmm.dll`;
- `winmm.dll`'s ordinal-only export 2 resolves at run time (the forward
  `winmm_orig.#2`);
- the A line of `steamwebhelper.exe` without the flag equals the A line of
  a run without the proxy with the same arguments (one has an umlaut).

## A new Wine version

When the runtime moves to a new CrossOver version, Wine's `winmm.spec` may
change. Then:

1. Copy `wine/dlls/winmm/winmm.spec` of the new sources to
   `steamfix/winmm.spec` and update the source note above.
2. Run `bash steamfix/gen-def.sh steamfix/winmm.spec`.
3. Update `WINMM_SPEC_SHA256` in `.github/workflows/steamfix.yml`.
4. Make a new release (`whfix-<n+1>`).

The workflow input `crossover_source_url` (with `crossover_source_sha256`)
compares `steamfix/winmm.spec` with the spec in a CrossOver tarball and
fails when they differ. The workflow also always checks that `winmm.def`
is the output of `gen-def.sh`.

## Release

Actions → **Build Steam webhelper fix** → **Run workflow**:

- `version`: `whfix-<n>`, for example `whfix-1`
- `publish`: create the release when the build and the tests pass

It runs on a GitHub-hosted Ubuntu runner (not on your Mac). It builds, runs
`test/run-tests.sh` under Ubuntu's Wine, checks that the tests fail with
`test/stub-proxy.c`, and packs:

```
windoof-steam-webhelper-<version>.tar.xz
  steam-webhelper/x86_64-windows/winmm.dll
  steam-webhelper/LICENSE
  steam-webhelper/README.md
windoof-steam-webhelper-<version>.tar.xz.sha256
```

The release notes contain the full `[[component]]` entry for the windoof
index, with the sha256.

What CI proves and what it does not: the tests run on Ubuntu's Wine 9, so
they prove the proxy's logic (the checks, the new W and A lines, the
forwards) on that Wine only. Loading the proxy and the renamed builtin
`winmm_orig.dll` in windoof's CrossOver runtime on macOS is checked by the
hand test on a Mac.

## Credits

The idea, a `winmm.dll` proxy that adds `--in-process-gpu` for
`steamwebhelper.exe` only, comes from
[homecla/sommelier](https://github.com/homecla/sommelier)
(`fixes/steam-webhelper`, release `steam-webhelper-v1`,
AGPL-3.0-or-later). This is our own implementation.

## License

GNU Affero General Public License v3.0 or later (`LICENSE` of this repo).
`winmm.spec` is part of Wine (GNU LGPL 2.1 or later).
