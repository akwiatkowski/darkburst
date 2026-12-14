# darkburst

Computational photography for cameras that don't do enough of it themselves.
Shoot a fast burst of raw frames, merge them on the computer, get one raw DNG
with less noise and more dynamic range, and develop it in darktable as usual.

First target: Olympus OM-D E-M1 Mark III. The approach is camera-agnostic: any
Bayer sensor that LibRaw reads will work.

## Status

Research phase, in Julia. What exists:

- [x] raw reading without demosaicing (LibRaw through a small C shim)
- [x] noise measurement per Bayer channel (in-frame and two-frame temporal)
- [ ] frame alignment (tile-based, coarse-to-fine)
- [ ] robust merge in the Bayer domain
- [ ] DNG writer
- [ ] super-resolution and gradient (GND) masks

Once the algorithm is settled it moves to C/OpenCL (as a darktable module) or Rust.

## Why a burst beats one frame

Random noise falls as 1/√N when N frames are averaged, so 16 frames give 4× less
noise, about +2 EV of clean shadows. Underexpose every frame enough to protect the
highlights and lift the shadows from the averaged data: that is HDR without
bracketing, the idea behind Google's HDR+ (Hasinoff et al., *Burst photography
for high dynamic range and low-light imaging on mobile cameras*, SIGGRAPH Asia 2016).

## Setup

Requires LibRaw (`brew install libraw`) and Julia via mise.

```sh
make shim   # compile csrc/ into build/libdarkburst_raw.dylib
make test   # run the test suite
```

Tests on a real camera file run when `DARKBURST_SAMPLE_RAW` points at a raw file,
or when ORFs are present in `$LLM_INPUT/photo/em1iii/`. Otherwise they are reported as skipped.

## Measuring a shot

```sh
mise exec -- julia --project=. bin/rawinfo.jl A.ORF        # metadata + noise of the centre patch
mise exec -- julia --project=. bin/rawinfo.jl A.ORF B.ORF  # temporal noise between two frames
```

## Camera setup (E-M1 Mark III)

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

## Layout

```
csrc/   C shim over LibRaw (stable small ABI, reused by the later C/Rust port)
src/    Julia module Darkburst
test/   test suite
bin/    command-line tools
```
