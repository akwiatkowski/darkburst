# SPDX-License-Identifier: GPL-3.0-or-later
"""
    Darkburst

Research code for merging handheld raw bursts (noise reduction, HDR, later
super-resolution) into a DNG that darktable can develop.

Pipeline (planned): read raw → align → merge in the Bayer domain → write DNG.
Implemented so far: raw reading (`read_raw`, `normalized`), noise measurement
(`patch_stats`, `pair_noise`, `snr_ev`), affine registration (`register`) and
noise-normalised motion detection (`motion_score`, `motion_mask`), used first to
repair moving foliage in Olympus/OM handheld high-res shots.
"""
module Darkburst

using Statistics: mean, median, quantile, std

export RawFrame, ShotMeta, ColorInfo, RawReadError, read_raw, normalized, bayer_position, cfa_string
export PositionStats, patch_stats, pair_noise, snr_ev
export bin_quads, box_downscale, bilinear, gaussian_blur
export AffineMap, nominal_map, warp, phase_correlation, TileMatch, match_tiles, fit_affine, register
export MotionAnalysis, motion_score, motion_mask
export tone, write_pgm, write_ppm, write_overlay
export blend_mosaic, to_dn, write_dng, copy_vendor_metadata

include("rawio.jl")
include("noise.jl")
include("imageops.jl")
include("registration.jl")
include("motion.jl")
include("preview.jl")
include("repair.jl")
include("dng.jl")

end # module
