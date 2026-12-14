# SPDX-License-Identifier: GPL-3.0-or-later
# Print raw metadata and noise of the centre patch.
#
#   mise exec -- julia --project=. bin/rawinfo.jl FRAME.ORF            # one frame: in-frame noise
#   mise exec -- julia --project=. bin/rawinfo.jl FRAME1.ORF FRAME2.ORF # two frames: temporal noise
#
# For a meaningful in-frame number, aim the centre at a uniform surface (grey card, clear sky).
# The two-frame mode works on any static scene, see `pair_noise`.

using Darkburst
using Printf: @printf, @sprintf

"Side of the square measurement patch in pixels (even, so every Bayer position is equally sampled)."
const PATCH_SIDE = 256

function centre_patch(img::AbstractMatrix)::Tuple{UnitRange{Int},UnitRange{Int}}
    rows, cols = size(img)
    r0 = 2 * ((rows - PATCH_SIDE) ÷ 4) + 1     # odd start → patch begins on Bayer position 1
    c0 = 2 * ((cols - PATCH_SIDE) ÷ 4) + 1
    return r0:(r0 + PATCH_SIDE - 1), c0:(c0 + PATCH_SIDE - 1)
end

function describe(frame::RawFrame)::Nothing
    m = frame.meta
    println(frame.path)
    @printf("  camera   %s %s\n", m.make, m.model)
    @printf("  exposure ISO %.0f, %s s, f/%.1f, %.1f mm\n", m.iso,
            m.shutter_s >= 1 ? @sprintf("%.1f", m.shutter_s) : @sprintf("1/%.0f", 1 / m.shutter_s),
            m.aperture, m.focal_mm)
    @printf("  mosaic   %d x %d, CFA %s\n", size(frame.mosaic, 2), size(frame.mosaic, 1), cfa_string(frame))
    @printf("  levels   black %s, white %.0f DN\n", join(string.(Int.(frame.black)), "/"), frame.white)
    return nothing
end

function report(title::String, stats::PositionStats, cfa::String)::Nothing
    println(title)
    snr = snr_ev(stats)
    for p in 1:4
        @printf("  %c  mean %.4f  noise %.5f  SNR %5.2f EV\n", cfa[p], stats.mean[p], stats.std[p], snr[p])
    end
    return nothing
end

function main(args::Vector{String})::Nothing
    1 <= length(args) <= 2 || error("usage: rawinfo.jl FRAME [SECOND_FRAME]")
    frames = read_raw.(args)
    foreach(describe, frames)

    a = normalized(frames[1])
    rows, cols = centre_patch(a)
    cfa = cfa_string(frames[1])
    report("in-frame noise, centre $(PATCH_SIDE)x$(PATCH_SIDE) (includes texture):",
           patch_stats(a, rows, cols), cfa)
    if length(frames) == 2
        report("temporal noise between both frames (texture cancelled):",
               pair_noise(a, normalized(frames[2]), rows, cols), cfa)
    end
    return nothing
end

main(ARGS)
