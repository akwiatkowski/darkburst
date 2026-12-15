# SPDX-License-Identifier: GPL-3.0-or-later
# Repair motion artifacts in a high-res mosaic by blending in a registered single frame.
#
# Everything stays a Bayer mosaic: for each HHHR photosite we sample the *same colour*
# from the ORI, at the position the registration maps it to, and mix the two with the
# soft motion mask. The result is still raw sensor data, so darktable demosaics,
# white-balances and develops it like any other raw file.
#
# Coordinate bookkeeping (all 1-based, [row, col]):
#   full-res pixel r        ↔ half-res (binned) coordinate b = (r + 0.5) / 2
#     (binned pixel i averages full-res rows 2i-1 and 2i, whose centre is 2i - 0.5)
#   half-res ORI coordinate q = A·b + t                     (the registration map)
#   full-res ORI coordinate   y = 2q - 0.5
#   colour plane of ORI with row offset d (0 or 1) holds full-res rows 2j - 1 + d,
#   so its plane index is    j = (y + 1 - d) / 2

"Half-res coordinate of full-res pixel index `i`."
binned_coord(i::Real)::Float64 = (i + 0.5) / 2

"Index in a colour plane (rows or cols with parity offset `d`) of full-res coordinate `y`."
plane_coord(y::Real, d::Int)::Float64 = (y + 1 - d) / 2

# Bayer position of the ORI whose colour matches `color` (LibRaw index 0..3). The two greens
# (1 and 3) are interchangeable; prefer the exact index, fall back to the other green.
function matching_position(cfa::NTuple{4,Int32}, color::Int32)::Int
    exact = findfirst(==(color), cfa)
    exact !== nothing && return exact
    green_twin = color == 1 ? Int32(3) : color == 3 ? Int32(1) : color
    other = findfirst(==(green_twin), cfa)
    other === nothing && throw(ArgumentError("colour $color not present in CFA $cfa"))
    return other
end

# The four colour planes of a mosaic, indexed by Bayer position.
colour_planes(img::AbstractMatrix)::NTuple{4,Matrix{Float32}} =
    ntuple(p -> Float32.(img[(p - 1) ÷ 2 + 1:2:end, (p - 1) % 2 + 1:2:end]), 4)

"""
    blend_mosaic(target, source, map, mask, gain) -> Matrix{Float32}

Blend two normalised mosaics (`RawFrame`s give the CFA layout):
`out = (1 - m)·target + m·gain·source(mapped)`, per photosite and per colour.

- `target`, `source`: frames, `target_img`/`source_img` their `normalized` mosaics
- `map`: registration from target half-res coordinates to source half-res coordinates
- `mask`: soft motion mask on the target half-res grid (0 keep target, 1 use source)
- `gain`: target/source brightness ratio from `motion_score`
Where the source has no data (outside its frame), the target is kept.
"""
function blend_mosaic(target::RawFrame, target_img::AbstractMatrix{<:Real},
                      source::RawFrame, source_img::AbstractMatrix{<:Real},
                      map::AffineMap, mask::AbstractMatrix{<:Real}, gain::Real)::Matrix{Float32}
    planes = colour_planes(source_img)
    # Bayer position in the source with the same colour as each target position.
    source_pos = ntuple(p -> matching_position(source.cfa, target.cfa[p]), 4)
    A, t = map.A, map.t
    out = Matrix{Float32}(undef, size(target_img))
    for c in axes(out, 2), r in axes(out, 1)
        value = Float32(target_img[r, c])
        br, bc = binned_coord(r), binned_coord(c)
        # Clamp: the outermost full-res pixels map just outside the half-res grid.
        m = bilinear(mask, clamp(br, 1, size(mask, 1)), clamp(bc, 1, size(mask, 2)))
        if !isnan(m) && m > 0
            qr = A[1, 1] * br + A[1, 2] * bc + t[1]
            qc = A[2, 1] * br + A[2, 2] * bc + t[2]
            sp = source_pos[bayer_position(r, c)]
            dr, dc = divrem(sp - 1, 2)
            s = bilinear(planes[sp], plane_coord(2qr - 0.5, dr), plane_coord(2qc - 0.5, dc))
            isnan(s) || (value = (1 - m) * value + m * Float32(gain) * s)
        end
        out[r, c] = value
    end
    return out
end

# RMS green checkerboard proxy, in normalised raw signal units. At one green phase,
# subtract the mean of the four diagonal samples of the other phase: the centred
# stencil cancels a linear ramp and retains a constant offset between the two greens.
# Fine detail and noise also contribute, so compare on the same core mask, not across shots.
function green_grid_rms(frame::RawFrame, target, repaired, mask)
    green_pos = findfirst(==(Int32(1)), frame.cfa)
    dr, dc = divrem(green_pos - 1, 2)
    target_power = repaired_power = 0.0
    count = 0
    for c in 2:size(mask, 2)-1, r in 2:size(mask, 1)-1
        # The stencil and the blend's bilinear mask footprint fit in these 3x3 quads.
        mask[r, c] == 1 || continue
        all(==(1), view(mask, r-1:r+1, c-1:c+1)) || continue
        y, x = 2r - 1 + dr, 2c - 1 + dc
        target_power += abs2(green_stencil(target, y, x))
        repaired_power += abs2(green_stencil(repaired, y, x))
        count += 1
    end
    return count == 0 ? (missing, missing, 0) :
           (sqrt(target_power / count), sqrt(repaired_power / count), count)
end

@inline function green_stencil(img, r, c)
    diagonal_mean = (img[r-1, c-1] + img[r+1, c-1] + img[r-1, c+1] + img[r+1, c+1]) / 4
    return img[r, c] - diagonal_mean
end

"""
    to_dn(frame, img) -> Matrix{UInt16}

Inverse of `normalized`: back to raw DN with the frame's black and white levels.
"""
function to_dn(frame::RawFrame, img::AbstractMatrix{<:Real})::Matrix{UInt16}
    out = Matrix{UInt16}(undef, size(img))
    for c in axes(img, 2), r in axes(img, 1)
        b = frame.black[bayer_position(r, c)]
        dn = img[r, c] * (frame.white - b) + b
        out[r, c] = round(UInt16, clamp(dn, 0, frame.white))
    end
    return out
end
