# SPDX-License-Identifier: GPL-3.0-or-later
# Motion detection between two registered images of the same moment.
#
# Idea: after registration, a static scene differs between the two images only by
# noise and by resolution. Both are suppressed by a light blur. What remains above the
# noise level is motion, or the merge artifacts it caused in the HHHR file.
#
# "Above the noise level" must depend on brightness: photon (shot) noise grows with
# signal, so a difference that is huge in a shadow is ordinary in a highlight. We use the
# standard raw-sensor noise model (Poisson-Gaussian):
#
#     σ²(L) = a + b·L
#
#   L — signal level (normalised, 0 = black, 1 = white)
#   a — signal-independent variance (read noise, quantisation)
#   b — shot-noise slope (photon counting: variance ∝ mean, scaled by the gain)
#
# Reference: A. Foi, M. Trimeche, V. Katkovnik, K. Egiazarian, "Practical
# Poissonian-Gaussian noise modeling and fitting for single-image raw-data",
# IEEE Trans. Image Processing 17(10), 2008.
#
# a and b are fitted to the data itself: the robust spread of the difference is measured
# per brightness bin, then the line is fitted while rejecting bins that do not follow it.
# That rejection matters: a bright moving object can fill a whole brightness bin, and a
# plain per-bin table would then call its own motion "noise".

"""
Result of `motion_score`:
- `target`, `reference`: the blurred target and the blurred, gain-matched source
- `gain`: brightness ratio target/source (the two files need not have identical scaling)
- `levels`, `sigmas`: measured robust σ of the difference per brightness bin (diagnostics)
- `noise_a`, `noise_b`: fitted noise model σ²(L) = a + b·L
- `score`: |difference| / σ(L); ~|N(0,1)| where static, ≫ 1 where moving
"""
struct MotionAnalysis
    target::Matrix{Float32}
    reference::Matrix{Float32}
    gain::Float64
    levels::Vector{Float64}
    sigmas::Vector{Float64}
    noise_a::Float64
    noise_b::Float64
    score::Matrix{Float32}
end

"Robust standard deviation: 1.4826·MAD equals σ for Gaussian data, ignores outliers."
robust_sigma(x::AbstractVector{<:Real})::Float64 = 1.4826 * median(abs.(x .- median(x)))

"""
    fit_noise_model(levels, sigmas; iterations=5) -> (a, b)

Fit σ² = a + b·L to per-bin measurements, dropping bins whose variance is more than 2x
off the current line (contaminated by motion). Falls back to a constant (b = 0) when the
data has no positive slope, e.g. a scene with a narrow brightness range.
"""
function fit_noise_model(levels::Vector{Float64}, sigmas::Vector{Float64}; iterations::Int=5)::Tuple{Float64,Float64}
    variances = sigmas .^ 2
    keep = trues(length(levels))
    a, b = median(variances), 0.0
    for _ in 1:iterations
        x, y = levels[keep], variances[keep]
        if length(x) >= 2 && maximum(x) > minimum(x)
            coef = [ones(length(x)) x] \ y
            a, b = coef[1], coef[2]
        end
        if b < 0 || a <= 0                       # unphysical fit: use a constant variance
            a, b = median(y), 0.0
        end
        model = a .+ b .* levels
        new_keep = (variances .< 2 .* model) .& (variances .> 0.5 .* model)
        count(new_keep) >= 2 || break
        new_keep == keep && break
        keep = new_keep
    end
    return a, b
end

"""
    motion_score(target, warped_source; blur_sigma=1.5, bins=32) -> MotionAnalysis

Compare `target` with `warped_source` (same grid, NaN = no data).

`blur_sigma` (in target pixels) hides the resolution difference: the ORI has ~1.57x
coarser pixels than the HHHR, so the HHHR shows edges the ORI cannot; σ = 1.5 px
smooths both to a common resolution while keeping leaf-sized motion visible.
"""
function motion_score(target::AbstractMatrix{<:Real}, warped_source::AbstractMatrix{<:Real};
                      blur_sigma::Real=1.5, bins::Int=32)::MotionAnalysis
    size(target) == size(warped_source) ||
        throw(DimensionMismatch("images differ: $(size(target)) vs $(size(warped_source))"))
    tb = gaussian_blur(target, blur_sigma)
    sb = gaussian_blur(warped_source, blur_sigma)
    valid = .!isnan.(tb) .& .!isnan.(sb)

    # Gain from mid-tones only: shadows are noise-dominated, near-white may clip.
    # Thresholds are fractions of the white level (signal normalised to [0, 1]).
    midtone = valid .& (sb .> 0.01f0) .& (sb .< 0.9f0)
    any(midtone) || throw(ErrorException("no mid-tone pixels to estimate the gain between images"))
    gain = median(tb[midtone] ./ sb[midtone])

    diff = tb .- Float32(gain) .* sb
    level = (tb .+ Float32(gain) .* sb) ./ 2

    # Equal-population brightness bins, so every bin has enough pixels for a stable MAD.
    valid_levels = Float64.(level[valid])
    edges = quantile(valid_levels, range(0, 1; length=bins + 1))
    valid_diffs = Float64.(diff[valid])
    levels, sigmas = Float64[], Float64[]
    for b in 1:bins
        in_bin = (valid_levels .>= edges[b]) .& (valid_levels .<= edges[b + 1])
        count(in_bin) >= 100 || continue        # too few pixels for a meaningful spread
        push!(levels, median(valid_levels[in_bin]))
        push!(sigmas, max(robust_sigma(valid_diffs[in_bin]), 1e-6))
    end
    length(levels) >= 2 || throw(ErrorException("not enough valid pixels to build a noise curve"))
    a, b = fit_noise_model(levels, sigmas)

    score = fill(NaN32, size(diff))
    for i in eachindex(diff)
        valid[i] || continue
        sigma = sqrt(max(a + b * level[i], 1e-12))   # 1e-12: guard against a zero model
        score[i] = abs(diff[i]) / sigma
    end
    return MotionAnalysis(tb, Float32(gain) .* sb, gain, levels, sigmas, a, b, score)
end

"""
    motion_mask(score; threshold=4.0, grow_sigma=4.0) -> Matrix{Float32}

Soft mask in [0, 1] of moving areas. Pixels with `score > threshold` are marked, then the
binary map is blurred and rescaled, which grows and feathers the regions. An isolated
noise pixel spreads to a peak of ~1/(2π·grow_sigma²) ≈ 0.01 and disappears below the
0.25 ramp, so the blur also removes speckle.

Threshold 4: for Gaussian noise P(|z| > 4) ≈ 6e-5, about 1000 false pixels in a
16-megapixel image, all isolated and therefore removed by the blur.
"""
function motion_mask(score::AbstractMatrix{<:Real}; threshold::Real=4.0, grow_sigma::Real=4.0)::Matrix{Float32}
    hits = Float32.(coalesce_nan.(score) .> threshold)
    spread = gaussian_blur(hits, grow_sigma)
    return clamp.(spread ./ 0.25f0, 0f0, 1f0)       # 0.25: a quarter of the neighbourhood flagged = fully masked
end

coalesce_nan(x::Real)::Float32 = isnan(x) ? 0f0 : Float32(x)
