# SPDX-License-Identifier: GPL-3.0-or-later
# Geometric registration of two images of the same scene.
#
# Use case: the HHHR ORF and its companion ORI are the same moment seen at two
# resolutions, so ORI → HHHR is (almost) an affine map: a scale of ~1.57, a small
# offset from different crops, maybe a tiny rotation. We estimate it from many local
# shifts instead of one global match, because moving leaves give wrong local shifts
# and must be voted out.
#
# Pipeline:
#   1. Nominal guess: scale = size ratio, centres aligned.
#   2. For tiles on a grid, resample the other image through the current map and
#      measure the residual shift with phase correlation.
#   3. Fit an affine map to all tile correspondences by least squares, drop outliers
#      (MAD rule), refit. Repeat 2-3 once with the refined map.

using FFTW: fft, ifft

"""
    AffineMap(A, t)

Maps a point p = [row, col] of the *target* image to `A * p + t` in the *source* image.
"""
struct AffineMap
    A::Matrix{Float64}   # 2x2 linear part (scale, rotation, shear)
    t::Vector{Float64}   # translation [row, col]
end

(m::AffineMap)(p::AbstractVector{<:Real})::Vector{Float64} = m.A * p .+ m.t

"Initial guess from image sizes: uniform scale, image centres aligned."
function nominal_map(target_size::Tuple{Int,Int}, source_size::Tuple{Int,Int})::AffineMap
    scale = (source_size[2] - 1) / (target_size[2] - 1)        # width ratio
    centre_t = [(target_size[1] + 1) / 2, (target_size[2] + 1) / 2]
    centre_s = [(source_size[1] + 1) / 2, (source_size[2] + 1) / 2]
    A = [scale 0.0; 0.0 scale]
    return AffineMap(A, centre_s .- A * centre_t)
end

"""
    warp(source, map, target_size) -> Matrix{Float32}

Resample `source` onto a grid of `target_size`: pixel p of the result is
`source` sampled at `map(p)` (bilinear). NaN where the map falls outside `source`.
"""
function warp(source::AbstractMatrix{<:Real}, map::AffineMap, target_size::Tuple{Int,Int})::Matrix{Float32}
    out = Matrix{Float32}(undef, target_size)
    A, t = map.A, map.t
    for c in 1:target_size[2], r in 1:target_size[1]
        y = A[1, 1] * r + A[1, 2] * c + t[1]
        x = A[2, 1] * r + A[2, 2] * c + t[2]
        out[r, c] = bilinear(source, y, x)
    end
    return out
end

# Hann window: tapers tile edges to zero so the FFT does not see a hard border
# (which would create a false correlation peak at zero shift).
hann(n::Int)::Vector{Float64} = [0.5 - 0.5cos(2π * (i - 0.5) / n) for i in 1:n]

"""
    phase_correlation(a, b) -> (shift::Tuple{Float64,Float64}, peak::Float64)

Shift `s = (row, col)` such that `a[p] ≈ b[p + s]`, with sub-pixel precision, and the
correlation peak height in [0, 1] as a confidence (≈1: clean match; < ~0.1: unreliable,
e.g. flat sky or moving foliage).

How it works: a shift in space is a linear phase ramp in frequency. Normalising the cross
power spectrum `F·conj(G) / |F·conj(G)|` keeps only that phase, and its inverse FFT is a
single sharp peak at the shift. Reference: C. D. Kuglin, D. C. Hines, "The phase correlation
image alignment method", Proc. IEEE Int. Conf. on Cybernetics and Society, 1975.
"""
function phase_correlation(a::AbstractMatrix{<:Real}, b::AbstractMatrix{<:Real})::Tuple{Tuple{Float64,Float64},Float64}
    size(a) == size(b) || throw(DimensionMismatch("tiles differ: $(size(a)) vs $(size(b))"))
    rows, cols = size(a)
    window = hann(rows) * hann(cols)'
    fa = fft((a .- mean(a)) .* window)
    fb = fft((b .- mean(b)) .* window)
    cross = fb .* conj.(fa)
    surface = real.(ifft(cross ./ max.(abs.(cross), 1e-12)))

    peak, idx = findmax(surface)
    r, c = Tuple(idx)
    # Indices past the middle wrap around to negative shifts (FFT is circular).
    wrap(i, n) = i - 1 > n ÷ 2 ? i - 1 - n : i - 1
    # Sub-pixel refinement from the peak m0 and its neighbours m1 (before) and p1 (after).
    # The phase-correlation peak of a fractional shift d is a sampled sinc, so the larger
    # neighbour n satisfies d = n / (n + m0). A parabola fit is biased towards whole pixels
    # (measured here: 0.30 instead of 0.40 px). Reference: H. Foroosh, J. B. Zerubia,
    # M. Berthod, "Extension of phase correlation to subpixel registration",
    # IEEE Trans. Image Processing 11(3), 2002.
    function refine(m1, m0, p1)
        p1 >= m1 && return p1 / (p1 + m0)
        return -m1 / (m1 + m0)
    end
    up, down = surface[mod1(r - 1, rows), c], surface[mod1(r + 1, rows), c]
    left, right = surface[r, mod1(c - 1, cols)], surface[r, mod1(c + 1, cols)]
    shift = (wrap(r, rows) + refine(up, peak, down), wrap(c, cols) + refine(left, peak, right))
    return shift, peak
end

"One tile correspondence: point in the target image and its matched point in the source."
struct TileMatch
    target::Vector{Float64}
    source::Vector{Float64}
    peak::Float64
end

"""
    match_tiles(target, source, map; tile=64, step=96, min_peak=0.15) -> Vector{TileMatch}

For a grid of tiles in `target`, resample `source` through `map` and measure the
residual shift. Tiles with a weak correlation peak (flat or moving content) are dropped.
"""
function match_tiles(target::AbstractMatrix{<:Real}, source::AbstractMatrix{<:Real}, map::AffineMap;
                     tile::Int=64, step::Int=96, min_peak::Float64=0.15)::Vector{TileMatch}
    warped = warp(source, map, size(target))
    half = tile ÷ 2
    matches = TileMatch[]
    rows, cols = size(target)
    for r0 in 1:step:(rows - tile + 1), c0 in 1:step:(cols - tile + 1)
        rr, cc = r0:(r0 + tile - 1), c0:(c0 + tile - 1)
        b = view(warped, rr, cc)
        any(isnan, b) && continue
        (shift, peak) = phase_correlation(view(target, rr, cc), b)
        peak >= min_peak || continue
        # Ignore shifts too large to be a refinement: they are wrapped false peaks.
        (abs(shift[1]) < half / 2 && abs(shift[2]) < half / 2) || continue
        centre = [r0 + half - 0.5, c0 + half - 0.5]
        push!(matches, TileMatch(centre, map(centre .+ collect(shift)), peak))
    end
    return matches
end

"""
    fit_affine(matches; iterations=5, k=3.0) -> (map, inliers::BitVector)

Least-squares affine fit `source ≈ A·target + t`, repeatedly dropping matches whose
residual exceeds `k` robust standard deviations (1.4826·MAD, which equals σ for Gaussian
errors but ignores a minority of wild outliers such as moving leaves).
"""
function fit_affine(matches::Vector{TileMatch}; iterations::Int=5, k::Float64=3.0)::Tuple{AffineMap,BitVector}
    n = length(matches)
    n >= 3 || throw(ArgumentError("need at least 3 tile matches to fit an affine map, got $n"))
    X = reduce(vcat, ([m.target[1] m.target[2] 1.0] for m in matches))
    Y = reduce(vcat, (m.source' for m in matches))
    inliers = trues(n)
    local coef
    for _ in 1:iterations
        sum(inliers) >= 3 || throw(ErrorException("registration failed: fewer than 3 inlier tiles left"))
        coef = X[inliers, :] \ Y[inliers, :]               # 3x2: rows = [row, col, 1] coefficients
        residual = vec(sqrt.(sum(abs2, X * coef .- Y; dims=2)))
        sigma = 1.4826 * median(residual[inliers])
        new_inliers = residual .<= max(k * sigma, 0.05)    # 0.05 px floor: avoid rejecting perfect fits
        new_inliers == inliers && break
        inliers = new_inliers
    end
    return AffineMap(Matrix(coef[1:2, :]'), coef[3, :]), inliers
end

"""
    register(target, source; passes=2) -> (map, matches, inliers)

Estimate the affine map from `target` pixel coordinates into `source` coordinates.
"""
function register(target::AbstractMatrix{<:Real}, source::AbstractMatrix{<:Real}; passes::Int=2)
    map = nominal_map(size(target), size(source))
    matches, inliers = TileMatch[], BitVector()
    for _ in 1:passes
        matches = match_tiles(target, source, map)
        map, inliers = fit_affine(matches)
    end
    return map, matches, inliers
end
