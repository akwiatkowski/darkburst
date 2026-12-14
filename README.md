# darkburst

Fixes the smeared, ghosted leaves that wind leaves in Olympus/OM handheld high-res
photos, without a reshoot. The camera already saves a sharp single frame (`.ORI`)
next to every high-res `.ORF`; darkburst finds where the high-res merge went wrong
and blends that frame in **at the raw-data level**, so you get a raw DNG back and
keep editing in darktable as usual.

- **No reshoot.** Uses the `.ORI` frame the camera stores anyway.
- **Stays raw.** Output is a Bayer-mosaic DNG. An existing darktable edit (`.ORF.xmp`) applies to it unchanged (checked with darktable 5.4.1).
- **Only where needed.** A pixel is replaced only where the two frames differ by more than measured sensor noise. Everything else keeps the full 50 MP high-res detail.
- **Precise.** On the test shot the two frames align to 0.33 px RMS (in `.ORI` pixels).
- **Fast.** About 10 s for a 50 MP OM-1 shot on an Apple M4 Pro, Julia start-up included.
- **Verified output.** The DNG reads back bit-exact through LibRaw and passes `exiftool -validate`.

```sh
$ mise exec -- julia --project=. bin/hhhr_repair.jl P5030063.ORF P5030063.ORI out/
registration: 923/938 tiles kept, RMS residual 0.332 ORI px
masked: 23.17 % of the frame (mask > 0.5)
wrote: ..., P5030063_repaired.dng
```

| Camera's high-res merge | darkburst repair |
|---|---|
| ![Leaves ghosted by the in-camera merge](docs/before.jpg) | ![Same crop after repair](docs/after.jpg) |

*OM-1, 12-100 mm at 47 mm, 1/200 s. The same darktable edit applied to both.*

> **Trade-off:** repaired areas have the single frame's resolution (20 MP) and noise.
> Moving leaves cannot hold 50 MP detail anyway: the data was never captured.

---

- [Getting started](#getting-started)
- [Repairing a shot](#repairing-a-shot)
- [How it works](#how-it-works)
- [Next: handheld bursts](#next-handheld-bursts)
- [Project layout](#project-layout)

## Getting started

Tested on macOS (Apple Silicon) only: the Makefile builds a `.dylib`.

1. Install LibRaw and [mise](https://mise.jdx.dev):
   ```sh
   brew install libraw mise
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
   One test is reported as *broken/skipped* unless you point it at a real raw file:
   `DARKBURST_SAMPLE_RAW=/absolute/path/to/file.ORF make test`.

## Repairing a shot

```sh
mise exec -- julia --project=. bin/hhhr_repair.jl PHOTO.ORF PHOTO.ORI OUTPUT_DIR
```

Writes to `OUTPUT_DIR`:

- **`PHOTO_repaired.dng`**: the repaired raw file (uncompressed, about 100 MB for 50 MP).
- **`overview_mask.png`**: the whole frame with repaired areas tinted red. Check this first.
- `overview_*.png`, `crop_*.png`: half-resolution grey previews of the high-res image, the aligned single frame and the difference map, plus 1:1 crops of the most repaired area.

**Reusing your existing edit:** in darktable, copy the history stack from the original
`.ORF` and paste it onto the DNG. From the command line:

```sh
/Applications/darktable.app/Contents/MacOS/darktable-cli \
  OUTPUT_DIR/PHOTO_repaired.dng PHOTO.ORF.xmp result.jpg
```

## How it works

1. **Read** both files as raw Bayer mosaics with LibRaw: no demosaicing, no colour processing.
2. **Align** the single frame to the high-res one: phase correlation on ~900 tiles gives local
   shifts, and a robust affine fit votes out tiles on moving leaves.
3. **Detect** motion: after a light blur that hides the resolution difference, a difference counts
   as motion only if it exceeds the sensor noise expected at that brightness. The noise model
   (σ² = a + b·signal) is fitted to the photo itself.
4. **Blend** per photosite and per colour, with a feathered mask, so there are no visible seams.
5. **Write** a DNG with the original black/white levels, colour matrix, white balance and EXIF.

Design decisions and rejected alternatives are in [ADR_DECISIONS.md](ADR_DECISIONS.md).

## Next: handheld bursts

The long-term goal is computational photography the camera does not do: shoot a fast
burst of raw frames, then merge them into one raw file with less noise and more dynamic range.

Random noise falls as 1/√N when N frames are averaged: 16 frames give 4× less noise,
about +2 EV of clean shadows. Underexpose every frame to protect the highlights and lift
the shadows from the average. That is HDR without bracketing, the idea behind Google's HDR+
(Hasinoff et al., *Burst photography for high dynamic range and low-light imaging on mobile
cameras*, SIGGRAPH Asia 2016).

Status:

- [x] raw reading, per-channel noise measurement
- [x] registration, motion detection, DNG writer (shared with the repair tool)
- [ ] tile-based alignment of burst frames
- [ ] robust merge in the Bayer domain
- [ ] super-resolution and gradient (GND) masks

Once the algorithm is settled it moves to C/OpenCL (as a darktable module) or Rust.

**Measuring noise** of a frame, or the temporal noise between two frames of a static scene:

```sh
mise exec -- julia --project=. bin/rawinfo.jl A.ORF
mise exec -- julia --project=. bin/rawinfo.jl A.ORF B.ORF
```

**Camera setup for bursts** (planned for E-M1 Mark III):

| Setting | Value | Why |
|---|---|---|
| Quality | RAW only | the merge needs sensor data |
| ISO | 200 (base) | ISO LOW cuts highlight headroom |
| Drive | silent (electronic) sequential, high speed | many frames in a fraction of a second |
| Focus / exposure | locked on the first frame | frames stay comparable |
| Exposure | −1 to −2 EV, protect highlights | shadows are recovered by averaging |
| Shutter | at least ~1/(2× equivalent focal length) | each frame sharp on its own |
| IS | S-IS AUTO | sub-pixel shake remains, useful for super-resolution |
| Long exposure NR | off | dark frames double the burst time |

Electronic shutter caveats: rolling-shutter skew on fast motion, banding under LED or fluorescent light.

## Project layout

```
csrc/   C layer over LibRaw (small stable ABI, reused by the later C/Rust port)
src/    Julia module Darkburst: raw I/O, noise, registration, motion, repair, DNG
test/   test suite (synthetic data, plus real files when available)
bin/    command-line tools: hhhr_repair.jl, rawinfo.jl
docs/   images for this README
```

## License

GPL-3.0-or-later, see [LICENSE](LICENSE). The same licence as darktable, so the code can
later move into a darktable module unchanged. LibRaw, used for reading raw files, is
dual-licensed LGPL-2.1 / CDDL-1.0; LGPL-2.1 is compatible with GPLv3.
