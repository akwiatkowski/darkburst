# SPDX-License-Identifier: GPL-3.0-or-later
# Quick-look image output without image libraries: binary PGM (grey) and PPM (colour),
# the simplest formats there are (a text header, then raw bytes). macOS converts them
# to PNG with `sips -s format png in.ppm --out out.png`.
# Format spec: https://netpbm.sourceforge.net/doc/ppm.html

"""
    tone(img; white=nothing) -> Matrix{Float32}

Linear sensor values → display values in [0, 1]: scale so `white` maps to 1 (default:
the 99.5th percentile, so a few specular highlights do not darken the preview), then
apply gamma 1/2.2 (approximately the sRGB transfer curve). NaN becomes 0.
"""
function tone(img::AbstractMatrix{<:Real}; white::Union{Nothing,Real}=nothing)::Matrix{Float32}
    finite = filter(!isnan, vec(img))
    w = white === nothing ? quantile(finite, 0.995) : white
    return [isnan(v) ? 0f0 : clamp(Float32(v / w), 0f0, 1f0)^(1 / 2.2f0) for v in img]
end

to_byte(v::Real)::UInt8 = round(UInt8, clamp(v, 0, 1) * 255)

"Write a grey image with values in [0, 1] as binary PGM."
function write_pgm(path::AbstractString, img::AbstractMatrix{<:Real})::Nothing
    rows, cols = size(img)
    open(path, "w") do io
        write(io, "P5\n$cols $rows\n255\n")
        write(io, [to_byte(img[r, c]) for c in 1:cols, r in 1:rows])   # row-major byte order
    end
    return nothing
end

"Write an RGB image given as three [0, 1] channels as binary PPM."
function write_ppm(path::AbstractString, red::AbstractMatrix{<:Real}, green::AbstractMatrix{<:Real},
                   blue::AbstractMatrix{<:Real})::Nothing
    size(red) == size(green) == size(blue) || throw(DimensionMismatch("channel sizes differ"))
    rows, cols = size(red)
    open(path, "w") do io
        write(io, "P6\n$cols $rows\n255\n")
        bytes = Vector{UInt8}(undef, 3 * rows * cols)
        i = 1
        for r in 1:rows, c in 1:cols
            bytes[i], bytes[i + 1], bytes[i + 2] = to_byte(red[r, c]), to_byte(green[r, c]), to_byte(blue[r, c])
            i += 3
        end
        write(io, bytes)
    end
    return nothing
end

"""
    write_overlay(path, grey, mask; alpha=0.6)

Grey image with `mask` (in [0, 1]) tinted red: quick visual check of a motion mask.
"""
function write_overlay(path::AbstractString, grey::AbstractMatrix{<:Real}, mask::AbstractMatrix{<:Real};
                       alpha::Real=0.6)::Nothing
    a = alpha .* mask
    write_ppm(path, grey .* (1 .- a) .+ a, grey .* (1 .- a), grey .* (1 .- a))
    return nothing
end
