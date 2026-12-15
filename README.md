# darkburst

Fixes the smeared, ghosted leaves that wind leaves in Olympus/OM **handheld high-res**
photos, without a reshoot. The camera already saves a sharp single frame (`.ORI`) next to
every high-res `.ORF`. darkburst finds where the high-res merge went wrong and blends that
frame in **at the raw-data level**. You get a raw DNG back and keep editing in darktable
as usual.

> **Proof of concept.** darkburst tests two ideas: repairing Olympus/OM handheld high-res
> shots, and laying the groundwork for a universal, smarter high-res + HDR merge of raw
> bursts. The research code is Julia. The settled algorithm is meant to move to Rust or
> into a darktable module.

- **No reshoot.** Uses the `.ORI` frame the camera stores anyway.
- **Stays raw.** The output is a Bayer-mosaic DNG. The batch applies the same darktable edit (`.ORF.xmp`) to both renders, but their final dimensions can differ.
- **Only where needed.** A pixel changes only where the two frames differ by more than the measured sensor noise. On the example shot, 67 % of photosites are bit-identical to the camera's high-res file.
- **Precise.** The single frame aligns to the high-res one with 0.33 px RMS error.
- **Fast.** About 10 s per 50 MP OM-1 shot on an Apple M4 Pro.
- **Batch-ready.** `make hhhr` processes every shot. After an algorithm change it redoes all of them; a new shot is processed alone.

```console
$ make hhhr
set     name      tiles_kept  tiles_total  rms_residual_px  scale_hhhr_per_ori  rotation_deg  gain    masked_pct  seconds
leaves  P5030063  923         938          0.332            1.5741              -0.0043       0.9948  23.17       6.7
```

| Camera's high-res merge | darkburst repair |
|---|---|
| ![Leaves ghosted by the in-camera high-res merge](docs/leaves_hhhr.jpg) | ![Same crop after repair: leaves sharp](docs/leaves_repaired.jpg) |

*1:1 crops. OM-1, M.12-100 mm F4 at 47 mm, 1/200 s, ISO 200. The same darktable edit is applied to both.*

> **Trade-off:** repaired areas get the single frame's resolution (20 MP instead of 50 MP)
> and its noise. Leaves that moved during the shot have no 50 MP detail to recover:
> it was never captured.

---

- [Results](#results)
- [Getting started](#getting-started)
- [Repairing your shots](#repairing-your-shots)
- [How it works](#how-it-works)
- [Research notes](#research-notes)
- [Known limitations](#known-limitations)
- [Roadmap](#roadmap)
- [Project layout](#project-layout)
- [License](#license)

## Results

**Where it repaired.** Red marks the areas taken from the single frame. Distant landscape,
sky and road keep the camera's high-res data:

![Whole frame with the repaired areas tinted red](docs/mask_overview.jpg)

**Bushes moving in the wind**, centre of the frame. Left to right: single frame (upscaled to
match), camera's high-res merge, darkburst repair:

![Single frame, camera high-res and repaired, side by side](docs/bushes_compare.jpg)

**Distant forest behind a moving birch.** Top to bottom: single frame (upscaled), camera's
high-res merge, darkburst repair. The forest stays high-res. The birch is repaired only
where the mask caught it (see [Known limitations](#known-limitations)):

![Single frame, camera high-res and repaired, stacked](docs/forest_compare.jpg)

## Getting started

Tested on macOS with Apple Silicon only: the Makefile builds a `.dylib`.

1. Install the tools. [mise](https://mise.jdx.dev) manages Julia. darktable and ImageMagick are only needed for renders and comparisons:
   ```sh
   brew install libraw exiftool imagemagick mise
   brew install --cask darktable
   ```
2. In the project directory, install Julia (version pinned in `mise.toml`):
   ```sh
   mise trust
   mise install
   ```
3. Build the small C layer over LibRaw:
   ```sh
   make shim
   ```
4. Install the Julia dependencies:
   ```sh
   mise exec -- julia --project=. -e 'using Pkg; Pkg.instantiate()'
   ```
5. Check that everything works:
   ```sh
   make test
   ```
   Tests that need a real camera file are reported as *broken* (skipped) unless you point
   them at one: `DARKBURST_SAMPLE_RAW=/absolute/path/to/file.ORF make test`.

## Repairing your shots

1. Put each high-res shot with its single frame, and optionally your darktable edit, into a set folder
   outside the repository:
   ```
   <shots>/<set>/P5030063.ORF
   <shots>/<set>/P5030063.ORI
   <shots>/<set>/P5030063.ORF.xmp     (optional)
   ```
   `<shots>` defaults to `~/projects/llm/input/photo/hhhr`; point `HHHR_IN` at your own folder.
   It must be a real directory, not a symlink (darktable-cli will not export symlinked files).
2. Run the batch serially to leave CPU headroom:
   ```sh
   make hhhr HHHR_IN=/path/to/shots
   ```
   darktable and ImageMagick default to two worker threads per invocation. Set
   `DARKTABLE_THREADS=1 MAGICK_THREAD_LIMIT=1` for lighter runs, or pass `-j2` to
   make if you want to run two jobs at once.
3. Look at the results in `output/hhhr/<set>/<NAME>/`:
   - **`<NAME>_repaired.dng`**: the repaired raw file to develop (uncompressed, about 100 MB at 50 MP).
   - **`compare_center.jpg`**, **`compare_full.jpg`**: single frame, high-res and repaired side by side, all rendered with the same edit.
   - **`overview_mask.png`**: where the repair happened.
   - `render_*.jpg`, `overview_*.png`, `crop_*.png`, `repair.log`, `stats.tsv`: renders, diagnostics, statistics.

   Open `output/hhhr/review.html` for the batch statistics, motion masks, and registered
   greyscale crops at the most-masked window. `output/hhhr/summary.tsv` includes a green
   checkerboard proxy (`grid_hhhr_rms`, `grid_repaired_rms`) on the fully masked interior.
   It measures the difference between Bayer green phases in normalised raw units; real
   texture and noise also contribute. Compare the readings within a shot, not between shots.

Other targets: `make hhhr-repair` builds only the DNGs (no darktable needed), `make hhhr-list`
shows the shots found, and `make -B hhhr` forces a full rerun. A single shot can also be
repaired directly:

```sh
mise exec -- julia --project=. bin/hhhr_repair.jl PHOTO.ORF PHOTO.ORI OUTPUT_DIR
```

## How it works

1. **Read** both files as raw Bayer mosaics with LibRaw: no demosaicing, no colour processing.
2. **Align** the single frame to the high-res one. Phase correlation on ~900 tiles gives local
   shifts with sub-pixel precision, and a robust affine fit votes out tiles on moving leaves.
3. **Detect** motion. After a light blur that hides the resolution difference, a difference
   counts as motion only if it exceeds the sensor noise expected at that brightness. The noise
   model (σ² = a + b·signal) is fitted to the photo itself.
4. **Blend** per photosite and per colour with a feathered mask, so no seams appear.
5. **Write** a DNG with the original black/white levels, colour matrix, white balance and EXIF,
   then copy the camera's maker notes. darktable needs them to apply the same lens correction
   as to the ORF: without them it scaled the image 0.7 % differently and lost ~4 % of fine detail.

Design decisions and rejected alternatives are in [ADR_DECISIONS.md](ADR_DECISIONS.md).

## Research notes

**The camera's high-res merge is not always sharper than one frame.** Fine detail of the
distant forest in the example shot, measured on raw data. The values are power spectral
density minus the noise measured on clear sky, per band of scene frequency (cycles per
single-frame pixel):

| Detail band | Single frame | Camera high-res | darkburst |
|---|---|---|---|
| coarse (0.05–0.15) | 356 | 357 | 356 |
| medium (0.15–0.30) | 19.9 | 19.0 | 18.8 |
| fine (0.30–0.50) | **2.45** | 1.89 | 1.87 |
| beyond single-frame resolution (0.50–0.78) | – | 0.12 | 0.12 |

In the finest band the single frame carries ~30 % more power, and the high-res file adds
little beyond the single frame's limit. Likely causes: distant trees swaying during the
sub-frame sequence, and resampling inside the camera's merge. Part of the single frame's
extra "detail" may be aliasing, which one frame cannot tell apart from real detail. This is
the motivation for the next step: choose the source per region by **measured detail**, not
only by detected motion.

## Known limitations

- **Limited camera coverage.** The batch has run on seven shots (five OM-1, two E-M1 III);
  the thresholds have not been tuned on a larger set.
- **Export geometry.** With darktable 5.4.1, the OM-1 repaired exports were 8158 px wide
  versus 8168 px for the ORF with the same edit; E-M1 III exports also differed.
- **Partial repairs at mask edges.** Thin, low-contrast moving parts (the birch above) can
  escape the mask and keep faint ghosts.
- **Repaired areas are 20 MP**, with the single frame's noise.
- **Large output.** The DNG is uncompressed: about 100 MB versus 41 MB for the ORF.
- **macOS only**, so far.

## Roadmap

- [x] Raw reading, per-channel noise measurement
- [x] Registration, motion detection, raw-domain repair, DNG writer
- [x] Batch processing with comparisons
- [ ] Detail-aware source selection (pick the sharper source per region)
- [ ] Merge of handheld raw bursts: noise reduction and HDR without bracketing, in the spirit of
      Google's HDR+ (Hasinoff et al., *Burst photography for high dynamic range and low-light
      imaging on mobile cameras*, SIGGRAPH Asia 2016)
- [ ] Super-resolution from handheld bursts (Wronski et al., *Handheld Multi-Frame
      Super-Resolution*, SIGGRAPH 2019)
- [ ] Port to Rust or a darktable module

For burst experiments, `bin/rawinfo.jl` measures per-channel noise of a frame, or the
temporal noise between two frames of a static scene:

```sh
mise exec -- julia --project=. bin/rawinfo.jl A.ORF [B.ORF]
```

## Project layout

```
csrc/   C layer over LibRaw (small stable ABI, reused by a later C/Rust port)
src/    Julia module Darkburst: raw I/O, noise, registration, motion, repair, DNG
test/   test suite (synthetic data, plus real files when available)
bin/    hhhr_repair.jl, rawinfo.jl, render.sh (darktable-cli), compare.sh
docs/   images for this README
```

## License

GPL-3.0-or-later, see [LICENSE](LICENSE). It is the same licence as darktable, so the code can
later move into a darktable module unchanged. LibRaw, used for reading raw files, is
dual-licensed LGPL-2.1 / CDDL-1.0, and LGPL-2.1 is compatible with GPLv3.
