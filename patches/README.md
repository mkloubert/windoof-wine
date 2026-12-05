# Patches for Wine

`scripts/build.sh` applies every `*.patch` file in this folder to the Wine
sources, in name order, before `configure`. If a patch does not apply
cleanly, the build stops.

Patches in `patches/mesa/` are not for Wine. `scripts/build-kosmickrisp.sh`
applies them to the Mesa sources (KosmicKrisp) before it builds Mesa.

These patches are part of Wine (or of a Wine fork) and keep Wine's license,
the GNU LGPL 2.1 or later. They are not covered by the AGPL of the build
scripts. Take them from their source. If one has to be adapted, say so at the
top of the patch file and in the table below.

| File | Source | Why |
|---|---|---|
| `0001-mfreadwrite-rely-on-video-processor-sample-allocator.patch` | [ValveSoftware/wine 164af86](https://github.com/ValveSoftware/wine/commit/164af86dd770f975cdff3e09884f14ebc14b856b) by Rémi Bernon (CodeWeavers) | Videos stay black with DXMT (Unity games, for example). The source reader made its own video textures without `D3D11_RESOURCE_MISC_SHARED`, so DXMT returns no shared handle. See [Wine bug 59432](https://bugs.winehq.org/show_bug.cgi?id=59432). A memory leak during video playback was reported with this patch. **Adapted:** the original also removed `MFUnlockWorkQueue(reader->queue)` from `src_reader_Release()`; we keep that line (as upstream Wine does). |
| `0002-dsound-build-mixer-with-sse2-on-i386.patch` | Own patch (windoof), not from upstream Wine. | The 32-bit `dsound.dll` mixed and resampled with x87 code, which Rosetta 2 emulates slowly. In Yuri's Revenge (32-bit) the `wine_dsound_mixer` thread used 100% of one core, and sound and game stuttered. The patch builds `mixer.c` and `dsound_convert.c` with `-msse2 -mfpmath=sse`. The 64-bit build does not change (SSE is its default). |
| `mesa/0001-kk-expose-fillModeNonSolid-through-Metal-s-triangle-fill-mode.patch` | [dappermint/winecx-gptk PR 17](https://github.com/dappermint/winecx-gptk/pull/17), patch by Nilton Perim Neto (Signed-off-by kept). It is a patch to Mesa (MIT), applied to Mesa at commit `681b4df9a55dd94315f87011ea9a6ec27d3a96bb`. The source repo states no license, so we keep the author line unchanged. | Real line fill mode through Metal: `VK_POLYGON_MODE_LINE` maps to Metal's line fill mode. Point mode is drawn as lines. DXVK 3.x requires `fillModeNonSolid` before it creates an adapter. |

When a new CrossOver version already contains a fix, remove the patch here.
