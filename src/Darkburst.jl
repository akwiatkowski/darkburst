"""
    Darkburst

Research code for merging handheld raw bursts (noise reduction, HDR, later
super-resolution) into a DNG that darktable can develop.

Pipeline (planned): read raw → align → merge in the Bayer domain → write DNG.
Implemented so far: raw reading (`read_raw`, `normalized`) and noise measurement
(`patch_stats`, `pair_noise`, `snr_ev`), the yardstick for every later step.
"""
module Darkburst

using Statistics: mean, std

export RawFrame, ShotMeta, RawReadError, read_raw, normalized, bayer_position, cfa_string
export PositionStats, patch_stats, pair_noise, snr_ev

include("rawio.jl")
include("noise.jl")

end # module
