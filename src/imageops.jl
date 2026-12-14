# SPDX-License-Identifier: GPL-3.0-or-later
# Basic image operations on single-channel Float32 images, indexed [row, col].
#
# Kept deliberately small and dependency-free: these are the building blocks the
# later C/OpenCL or Rust port has to reproduce exactly, so they should be easy to read.

"""
    bin_quads(mosaic) -> Matrix{Float32}

Half-resolution grey image: each 2x2 Bayer quad (R, G, G, B) is averaged into one pixel.
This is the cheapest way to compare two raw files without demosaicing. Colour is lost,
but brightness and structure remain, which is all registration and motion detection need.
A trailing odd row or column is dropped.
"""
function bin_quads(mosaic::AbstractMatrix{<:Real})::Matrix{Float32}
    rows, cols = size(mosaic) .÷ 2
    out = Matrix{Float32}(undef, rows, cols)
    for c in 1:cols, r in 1:rows
        r0, c0 = 2r - 1, 2c - 1
        out[r, c] = (mosaic[r0, c0] + mosaic[r0, c0 + 1] + mosaic[r0 + 1, c0] + mosaic[r0 + 1, c0 + 1]) / 4
    end
    return out
end

"""
    box_downscale(img, factor) -> Matrix{Float32}

Shrink by an integer `factor`, averaging each `factor x factor` block (used for previews).
"""
function box_downscale(img::AbstractMatrix{<:Real}, factor::Int)::Matrix{Float32}
    factor >= 1 || throw(ArgumentError("factor must be >= 1, got $factor"))
    rows, cols = size(img) .÷ factor
    out = Matrix{Float32}(undef, rows, cols)
    for c in 1:cols, r in 1:rows
        block = view(img, (r - 1) * factor + 1:r * factor, (c - 1) * factor + 1:c * factor)
        out[r, c] = sum(block) / factor^2
    end
    return out
end

"""
    bilinear(img, y, x) -> Float32

Sample `img` at fractional position (y = row, x = col), 1-based. Returns NaN outside the
image, so callers can tell "no data" from "black".
"""
@inline function bilinear(img::AbstractMatrix{<:Real}, y::Real, x::Real)::Float32
    rows, cols = size(img)
    (1 <= y <= rows && 1 <= x <= cols) || return NaN32
    r0, c0 = min(floor(Int, y), rows - 1), min(floor(Int, x), cols - 1)
    r0, c0 = max(r0, 1), max(c0, 1)
    fy, fx = Float32(y - r0), Float32(x - c0)
    top = (1 - fx) * img[r0, c0] + fx * img[r0, c0 + 1]
    bottom = (1 - fx) * img[r0 + 1, c0] + fx * img[r0 + 1, c0 + 1]
    return (1 - fy) * top + fy * bottom
end

# Normalised 1-D Gaussian kernel, truncated at ±3σ (99.7 % of the weight).
function gaussian_kernel(sigma::Real)::Vector{Float32}
    sigma > 0 || throw(ArgumentError("sigma must be positive, got $sigma"))
    radius = ceil(Int, 3sigma)
    k = Float32[exp(-x^2 / (2sigma^2)) for x in -radius:radius]
    return k ./ sum(k)
end

"""
    gaussian_blur(img, sigma) -> Matrix{Float32}

Separable Gaussian blur (rows, then columns). Edges are handled by renormalising the
kernel over the pixels that exist, so borders do not darken. NaN pixels are treated as
missing and excluded the same way.
"""
function gaussian_blur(img::AbstractMatrix{<:Real}, sigma::Real)::Matrix{Float32}
    k = gaussian_kernel(sigma)
    tmp = blur_along(Float32.(img), k, 1)
    return blur_along(tmp, k, 2)
end

function blur_along(img::Matrix{Float32}, k::Vector{Float32}, dim::Int)::Matrix{Float32}
    radius = length(k) ÷ 2
    out = similar(img)
    rows, cols = size(img)
    for c in 1:cols, r in 1:rows
        acc = 0f0
        weight = 0f0
        for (i, w) in enumerate(k)
            offset = i - radius - 1
            rr, cc = dim == 1 ? (r + offset, c) : (r, c + offset)
            (1 <= rr <= rows && 1 <= cc <= cols) || continue
            v = img[rr, cc]
            isnan(v) && continue
            acc += w * v
            weight += w
        end
        out[r, c] = weight > 0 ? acc / weight : NaN32
    end
    return out
end
