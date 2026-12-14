# SPDX-License-Identifier: GPL-3.0-or-later
# Noise measurement on Bayer mosaics.
#
# This is how we will judge every later step ("is the merge actually better?"),
# so it is measured per 2x2 position: R, G, B and G2 have different signal levels
# and therefore different noise, and mixing them would give a meaningless number.
#
# Two ways to measure noise on a patch:
#
# 1. `patch_stats` — standard deviation inside one frame. Only valid on a truly
#    uniform surface: any real texture (paper grain, a wall's structure, vignetting)
#    is counted as "noise".
# 2. `pair_noise` — the difference of two frames of the same scene. Texture is
#    identical in both and cancels out; the random noise does not. If each frame has
#    noise σ, the difference has σ·√2 (variances add), so σ = std(a - b) / √2.
#    This is the classic photon-transfer-curve technique, see
#    J. R. Janesick, "Photon Transfer: DN → λ", SPIE Press, 2007, ch. 5.

"Mean and standard deviation per 2x2 Bayer position (index as `bayer_position`)."
struct PositionStats
    mean::NTuple{4,Float64}
    std::NTuple{4,Float64}
end

"""
    snr_ev(stats) -> NTuple{4,Float64}

Signal-to-noise ratio per position in EV (stops): `log2(mean / std)`.
+1 EV means twice the SNR. Averaging N frames ideally gains `0.5 * log2(N)` EV
(16 frames → +2 EV), because random noise falls as 1/√N.
"""
snr_ev(stats::PositionStats)::NTuple{4,Float64} =
    ntuple(p -> log2(stats.mean[p] / stats.std[p]), 4)

# Rows/cols of `range` belonging to Bayer row or column parity `offset` (0 or 1).
function parity_subrange(range::AbstractUnitRange{<:Integer}, offset::Int)::StepRange{Int,Int}
    start = first(range) + mod(offset - (first(range) - 1), 2)
    return start:2:last(range)
end

# All pixels of position `p` inside the patch, as a view (no copy).
function position_view(img::AbstractMatrix, rows::AbstractUnitRange{<:Integer},
                       cols::AbstractUnitRange{<:Integer}, p::Int)
    row_offset, col_offset = divrem(p - 1, 2)
    return view(img, parity_subrange(rows, row_offset), parity_subrange(cols, col_offset))
end

function check_patch(img::AbstractMatrix, rows::AbstractUnitRange{<:Integer},
                     cols::AbstractUnitRange{<:Integer})::Nothing
    checkbounds(img, rows, cols)
    # Fewer than 2x2 samples per position gives no usable standard deviation.
    (length(rows) >= 4 && length(cols) >= 4) ||
        throw(ArgumentError("patch must be at least 4x4 pixels, got $(length(rows))x$(length(cols))"))
    return nothing
end

"""
    patch_stats(img, rows, cols) -> PositionStats

Mean and standard deviation per Bayer position inside `img[rows, cols]`.
`img` is a mosaic, normally `normalized(frame)`. Use on uniform surfaces only.
"""
function patch_stats(img::AbstractMatrix{<:Real}, rows::AbstractUnitRange{<:Integer},
                     cols::AbstractUnitRange{<:Integer})::PositionStats
    check_patch(img, rows, cols)
    views = ntuple(p -> position_view(img, rows, cols, p), 4)
    return PositionStats(ntuple(p -> mean(views[p]), 4), ntuple(p -> std(views[p]), 4))
end

"""
    pair_noise(a, b, rows, cols) -> PositionStats

Temporal noise from two frames of the same static scene, per Bayer position.
`mean` is the mean signal of both frames, `std` the per-frame noise `std(a - b) / √2`.
Insensitive to texture in the scene, unlike `patch_stats`.
"""
function pair_noise(a::AbstractMatrix{<:Real}, b::AbstractMatrix{<:Real},
                    rows::AbstractUnitRange{<:Integer}, cols::AbstractUnitRange{<:Integer})::PositionStats
    size(a) == size(b) || throw(DimensionMismatch("frames differ in size: $(size(a)) vs $(size(b))"))
    check_patch(a, rows, cols)

    means = ntuple(4) do p
        (mean(position_view(a, rows, cols, p)) + mean(position_view(b, rows, cols, p))) / 2
    end
    noises = ntuple(4) do p
        std(position_view(a, rows, cols, p) .- position_view(b, rows, cols, p)) / sqrt(2)
    end
    return PositionStats(means, noises)
end
